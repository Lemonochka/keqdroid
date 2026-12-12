import 'package:dynamic_color/dynamic_color.dart';
import 'package:flutter/material.dart';
import 'package:material_color_utilities/material_color_utilities.dart';

import '../models/app_settings.dart';
import 'gtk_css_colors.dart';

@immutable
class SystemThemeSnapshot {
  final ColorScheme light;
  final ColorScheme dark;
  final Brightness? brightness;
  final String source;

  const SystemThemeSnapshot({
    required this.light,
    required this.dark,
    required this.source,
    this.brightness,
  });

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is SystemThemeSnapshot &&
          light == other.light &&
          dark == other.dark &&
          brightness == other.brightness &&
          source == other.source;

  @override
  int get hashCode => Object.hash(light, dark, brightness, source);
}

Brightness resolveSystemBrightness({
  required Brightness platformBrightness,
  SystemThemeSnapshot? snapshot,
  bool isWatch = false,
}) {
  if (snapshot?.brightness != null) return snapshot!.brightness!;
  // на Wear OS интерфейс всегда тёмный, но прошивки не ставят UI_MODE_NIGHT_YES, и FlutterView шлёт light
  if (isWatch) return Brightness.dark;
  return platformBrightness;
}

ThemeMode resolveThemeMode(
  AppSettings settings,
  SystemThemeSnapshot? snapshot, {
  Brightness? platformBrightness,
  bool isWatch = false,
  bool snapshotSettled = true,
}) {
  final effectiveSystem = platformBrightness == null
      ? snapshot?.brightness
      : resolveSystemBrightness(
          platformBrightness: platformBrightness,
          snapshot: snapshot,
          isWatch: isWatch,
        );
  final pinChanged =
      snapshotSettled &&
      !settings.followSystemBrightness &&
      effectiveSystem != null &&
      settings.systemBrightnessAtPin != null &&
      settings.systemBrightnessAtPin != effectiveSystem.name;
  if (!settings.followSystemBrightness && !pinChanged) {
    return settings.darkTheme ? ThemeMode.dark : ThemeMode.light;
  }
  // режим дота берём из тех же цветов: CSS и dconf пишутся не одновременно,
  // а цвета и режим из одного файла не могут разойтись даже на кадр
  if (snapshot?.brightness != null) {
    return snapshot!.brightness == Brightness.dark
        ? ThemeMode.dark
        : ThemeMode.light;
  }
  if (isWatch) return ThemeMode.dark;
  return ThemeMode.system;
}

SystemThemeSnapshot snapshotFromSeed(Color seed, {required String source}) {
  return SystemThemeSnapshot(
    light: ColorScheme.fromSeed(
      seedColor: seed,
      brightness: Brightness.light,
    ).harmonized(),
    dark: ColorScheme.fromSeed(
      seedColor: seed,
      brightness: Brightness.dark,
    ).harmonized(),
    source: source,
  );
}

// ignore: deprecated_member_use
SystemThemeSnapshot snapshotFromCorePalette(
  // ignore: deprecated_member_use
  CorePalette palette, {
  String source = 'android-palette',
}) {
  return SystemThemeSnapshot(
    light: palette.toColorScheme(brightness: Brightness.light).harmonized(),
    dark: palette.toColorScheme(brightness: Brightness.dark).harmonized(),
    source: source,
  );
}

SystemThemeSnapshot snapshotFromGtkPalette(
  GtkCssPalette palette, {
  String source = 'gtk-css',
}) {
  final active = palette.active;
  if (active != null) {
    if (active.surface == null) {
      return snapshotFromSeed(active.primary, source: source);
    }
    final mode = brightnessOfColor(active.surface!);
    final primaryScheme = schemeFromRoles(active, brightnessOverride: mode);
    final opposite = mode == Brightness.dark
        ? Brightness.light
        : Brightness.dark;
    final oppositeScheme = ColorScheme.fromSeed(
      seedColor: active.primary,
      brightness: opposite,
    );
    return SystemThemeSnapshot(
      light: mode == Brightness.light ? primaryScheme : oppositeScheme,
      dark: mode == Brightness.dark ? primaryScheme : oppositeScheme,
      brightness: mode,
      source: source,
    );
  }

  final lightRoles = palette.light;
  final darkRoles = palette.dark;
  final fallbackPrimary = (lightRoles ?? darkRoles)!.primary;
  return SystemThemeSnapshot(
    light: lightRoles != null
        ? schemeFromRoles(lightRoles, brightnessOverride: Brightness.light)
        : ColorScheme.fromSeed(
            seedColor: fallbackPrimary,
            brightness: Brightness.light,
          ),
    dark: darkRoles != null
        ? schemeFromRoles(darkRoles, brightnessOverride: Brightness.dark)
        : ColorScheme.fromSeed(
            seedColor: fallbackPrimary,
            brightness: Brightness.dark,
          ),
    source: source,
  );
}

Brightness brightnessOfColor(Color color) =>
    ColorUtils.lstarFromArgb(color.toARGB32()) < 50.0
    ? Brightness.dark
    : Brightness.light;

// цвета дота не прогоняются через harmonized(), чтобы сохранять точные значения
ColorScheme schemeFromRoles(
  GtkColorRoles roles, {
  Brightness? brightnessOverride,
}) {
  final brightness =
      brightnessOverride ??
      (roles.surface != null
          ? brightnessOfColor(roles.surface!)
          : Brightness.light);
  final seed = ColorScheme.fromSeed(
    seedColor: roles.primary,
    brightness: brightness,
  );

  final primary = roles.primary;
  final onPrimary = _pickContrasting(
    preferred: roles.onPrimary,
    seedFallback: seed.onPrimary,
    background: primary,
  );

  final error = roles.error ?? seed.error;
  final onError = roles.error != null
      ? _pickContrasting(
          preferred: null,
          seedFallback: seed.onError,
          background: error,
        )
      : seed.onError;

  final surface = roles.surface;
  if (surface == null) {
    return seed.copyWith(
      primary: primary,
      onPrimary: onPrimary,
      surfaceTint: primary,
      error: error,
      onError: onError,
    );
  }

  final onSurface = _pickContrasting(
    preferred: roles.onSurface,
    seedFallback: seed.onSurface,
    background: surface,
  );

  final isDark = brightness == Brightness.dark;
  final surfaceContainerLowest = Color.lerp(
    surface,
    isDark ? Colors.black : Colors.white,
    isDark ? 0.30 : 0.60,
  )!;
  final surfaceDim = isDark ? surface : Color.lerp(surface, onSurface, 0.10)!;
  final surfaceBright = isDark
      ? Color.lerp(surface, onSurface, 0.16)!
      : surface;

  final Color surfaceContainerLow;
  final Color surfaceContainer;
  final Color surfaceContainerHigh;
  final Color surfaceContainerHighest;

  final card = roles.surfaceContainer;
  if (card != null && card != surface) {
    final cardLighter =
        ColorUtils.lstarFromArgb(card.toARGB32()) >=
        ColorUtils.lstarFromArgb(surface.toARGB32());
    final stepTarget = cardLighter
        ? (isDark ? onSurface : Colors.white)
        : (isDark ? Colors.black : onSurface);
    surfaceContainerLow = Color.lerp(surface, card, 0.5)!;
    surfaceContainer = card;
    surfaceContainerHigh = Color.lerp(card, stepTarget, 0.04)!;
    surfaceContainerHighest = Color.lerp(card, stepTarget, 0.09)!;
  } else {
    surfaceContainerLow = Color.lerp(surface, onSurface, isDark ? 0.04 : 0.03)!;
    surfaceContainer = Color.lerp(surface, onSurface, isDark ? 0.07 : 0.05)!;
    surfaceContainerHigh = Color.lerp(
      surface,
      onSurface,
      isDark ? 0.11 : 0.07,
    )!;
    surfaceContainerHighest = Color.lerp(
      surface,
      onSurface,
      isDark ? 0.15 : 0.10,
    )!;
  }

  final variantCandidate = Color.lerp(onSurface, surface, 0.25)!;
  final onSurfaceVariant = _contrastRatio(variantCandidate, surface) >= 3.0
      ? variantCandidate
      : onSurface;
  final outline = Color.lerp(surface, onSurface, 0.45)!;
  final outlineVariant = Color.lerp(surface, onSurface, 0.18)!;

  return seed.copyWith(
    primary: primary,
    onPrimary: onPrimary,
    surface: surface,
    onSurface: onSurface,
    onSurfaceVariant: onSurfaceVariant,
    surfaceDim: surfaceDim,
    surfaceBright: surfaceBright,
    surfaceContainerLowest: surfaceContainerLowest,
    surfaceContainerLow: surfaceContainerLow,
    surfaceContainer: surfaceContainer,
    surfaceContainerHigh: surfaceContainerHigh,
    surfaceContainerHighest: surfaceContainerHighest,
    outline: outline,
    outlineVariant: outlineVariant,
    surfaceTint: primary,
    error: error,
    onError: onError,
  );
}

const double _minRoleContrast = 3.0;

double _contrastRatio(Color a, Color b) => Contrast.ratioOfTones(
  ColorUtils.lstarFromArgb(a.toARGB32()),
  ColorUtils.lstarFromArgb(b.toARGB32()),
);

Color _pickContrasting({
  required Color? preferred,
  required Color seedFallback,
  required Color background,
}) {
  if (preferred != null &&
      _contrastRatio(preferred, background) >= _minRoleContrast) {
    return preferred;
  }
  if (_contrastRatio(seedFallback, background) >= _minRoleContrast) {
    return seedFallback;
  }
  return _contrastRatio(Colors.white, background) >=
          _contrastRatio(Colors.black, background)
      ? Colors.white
      : Colors.black;
}
