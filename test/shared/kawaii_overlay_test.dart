import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keqdroid/app/app.dart';
import 'package:keqdroid/shared/ui/kawaii_decorations.dart';
import 'package:material_color_utilities/material_color_utilities.dart' as mcu;

void main() {
  Widget host(
    KawaiiFlavor flavor,
    Brightness brightness, {
    bool tickerEnabled = true,
    bool disableAnimations = false,
  }) => MaterialApp(
    themeAnimationDuration: Duration.zero,
    theme: ThemeData(useMaterial3: true, brightness: brightness),
    darkTheme: ThemeData(useMaterial3: true, brightness: Brightness.dark),
    themeMode: brightness == Brightness.dark ? ThemeMode.dark : ThemeMode.light,
    builder: (context, child) => MediaQuery(
      data: MediaQuery.of(context).copyWith(disableAnimations: disableAnimations),
      child: TickerMode(enabled: tickerEnabled, child: child!),
    ),
    home: KawaiiOverlay(flavor: flavor, child: const SizedBox.expand()),
  );

  testWidgets('overlay paints stickers and rain without exceptions', (
    tester,
  ) async {
    for (final flavor in [KawaiiFlavor.sakura, KawaiiFlavor.lavender]) {
      for (final brightness in Brightness.values) {
        await tester.pumpWidget(host(flavor, brightness));
        for (var i = 0; i < 6; i++) {
          await tester.pump(const Duration(seconds: 10));
          expect(tester.takeException(), isNull);
        }
      }
    }
    await tester.pumpWidget(const SizedBox());
  });

  test('kawaii presets provide monotonic coordinated palettes in light, dark, and AMOLED', () {
    for (final (id, expectedHueMin, expectedHueMax) in [
      ('sakura_sky', 325.0, 360.0),
      ('lavender_milk', 255.0, 315.0),
    ]) {
      final preset = resolveThemePreset(id);
      expect(preset.flair, isTrue);

      final light = buildPresetScheme(preset, Brightness.light);
      final lightSteps = [
        light.surfaceContainerHigh,
        light.surfaceContainer,
        light.surfaceContainerLow,
        light.surface,
        light.surfaceContainerLowest,
      ].map((c) => c.computeLuminance()).toList();
      for (var i = 1; i < lightSteps.length; i++) {
        expect(lightSteps[i], greaterThan(lightSteps[i - 1]));
      }

      final dark = buildPresetScheme(preset, Brightness.dark);
      final amoled = applyAmoledBlack(dark);
      final darkSteps = [
        amoled.surface,
        amoled.surfaceContainerLowest,
        amoled.surfaceContainerLow,
        amoled.surfaceContainer,
        amoled.surfaceContainerHigh,
        amoled.surfaceContainerHighest,
      ].map((c) => c.computeLuminance()).toList();
      for (var i = 1; i < darkSteps.length; i++) {
        expect(darkSteps[i], greaterThan(darkSteps[i - 1]));
      }

      final primaryHue = mcu.Hct.fromInt(light.primary.toARGB32()).hue;
      expect(primaryHue, inInclusiveRange(expectedHueMin, expectedHueMax));

      final tertHue = mcu.Hct.fromInt(light.tertiaryContainer.toARGB32()).hue;
      expect(tertHue, isNot(inInclusiveRange(65.0, 220.0)));
    }

    expect(resolveThemePreset('sakura_sky').kawaii, KawaiiFlavor.sakura);
    expect(resolveThemePreset('lavender_milk').kawaii, KawaiiFlavor.lavender);
    expect(resolveThemePreset('nope').id, kThemePresets.first.id);
  });

  testWidgets('overlay mutes clock on TickerMode off and disableAnimations, with zero widget rebuilds', (
    tester,
  ) async {
    await tester.pumpWidget(
      host(KawaiiFlavor.sakura, Brightness.light, tickerEnabled: true),
    );
    await tester.pump(const Duration(milliseconds: 50));

    var scheduledBuilds = 0;
    final owner = tester.binding.buildOwner!;
    final prev = owner.onBuildScheduled;
    owner.onBuildScheduled = () {
      scheduledBuilds++;
      prev?.call();
    };
    try {
      for (var i = 0; i < 6; i++) {
        await tester.pump(const Duration(milliseconds: 32));
      }
      expect(scheduledBuilds, 0);
    } finally {
      owner.onBuildScheduled = prev;
    }

    await tester.pumpWidget(
      host(KawaiiFlavor.sakura, Brightness.light, tickerEnabled: false),
    );
    await tester.pump();
    expect(tester.binding.hasScheduledFrame, isFalse);

    await tester.pumpWidget(
      host(KawaiiFlavor.lavender, Brightness.dark, disableAnimations: true),
    );
    await tester.pump();
    expect(tester.binding.hasScheduledFrame, isFalse);
    expect(tester.takeException(), isNull);
  });

  testWidgets('overlay preserves chromatic sprite colors in atlas draw', (
    tester,
  ) async {
    final key = GlobalKey();
    final preset = resolveThemePreset('sakura_sky');
    final scheme = buildPresetScheme(preset, Brightness.light);

    await tester.pumpWidget(
      MaterialApp(
        themeAnimationDuration: Duration.zero,
        theme: ThemeData(useMaterial3: true, colorScheme: scheme),
        home: Center(
          child: SizedBox(
            width: 400,
            height: 600,
            child: RepaintBoundary(
              key: key,
              child: const KawaiiOverlay(
                flavor: KawaiiFlavor.sakura,
                child: ColoredBox(color: Colors.black),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump(const Duration(seconds: 5));

    var chromaticPixels = 0;
    await tester.runAsync(() async {
      final boundary =
          key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
      final image = await boundary.toImage(pixelRatio: 1.0);
      try {
        final data = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
        final bytes = data!.buffer.asUint8List();
        for (var i = 0; i + 3 < bytes.length; i += 4) {
          final r = bytes[i];
          final g = bytes[i + 1];
          final b = bytes[i + 2];
          if ((r - g).abs() >= 20 || (b - g).abs() >= 20) {
            chromaticPixels++;
          }
        }
      } finally {
        image.dispose();
      }
    });

    expect(
      chromaticPixels,
      greaterThan(100),
      reason: 'Sprites must keep chromatic atlas colors rather than pure white',
    );
    await tester.pumpWidget(const SizedBox());
  });
}
