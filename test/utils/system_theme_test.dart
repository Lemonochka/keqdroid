import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keqdroid/models/app_settings.dart';
import 'package:keqdroid/utils/gtk_css_colors.dart';
import 'package:keqdroid/utils/system_theme.dart';
import 'package:material_color_utilities/material_color_utilities.dart';

double _contrast(Color a, Color b) => Contrast.ratioOfTones(
  ColorUtils.lstarFromArgb(a.toARGB32()),
  ColorUtils.lstarFromArgb(b.toARGB32()),
);

void main() {
  group('schemeFromRoles', () {
    test(
      'keeps exact dot roles and steps surface containers from dot surface',
      () {
        const roles = GtkColorRoles(
          primary: Color(0xFFD0BCFF),
          onPrimary: Color(0xFF381E72),
          surface: Color(0xFF1A1412),
          onSurface: Color(0xFFEFE5DC),
          error: Color(0xFFFFB4AB),
        );

        final scheme = schemeFromRoles(roles);
        expect(scheme.brightness, Brightness.dark);
        expect(scheme.primary, const Color(0xFFD0BCFF));
        expect(scheme.onPrimary, const Color(0xFF381E72));
        expect(scheme.surface, const Color(0xFF1A1412));
        expect(scheme.onSurface, const Color(0xFFEFE5DC));
        expect(scheme.error, const Color(0xFFFFB4AB));

        // градация контейнеров тёмной темы: lowest < surface < low < container < high < highest
        final lLowest = ColorUtils.lstarFromArgb(
          scheme.surfaceContainerLowest.toARGB32(),
        );
        final lSurface = ColorUtils.lstarFromArgb(scheme.surface.toARGB32());
        final lLow = ColorUtils.lstarFromArgb(
          scheme.surfaceContainerLow.toARGB32(),
        );
        final lMid = ColorUtils.lstarFromArgb(
          scheme.surfaceContainer.toARGB32(),
        );
        final lHigh = ColorUtils.lstarFromArgb(
          scheme.surfaceContainerHigh.toARGB32(),
        );
        final lHighest = ColorUtils.lstarFromArgb(
          scheme.surfaceContainerHighest.toARGB32(),
        );
        expect(lLowest, lessThan(lSurface));
        expect(lSurface, lessThan(lLow));
        expect(lLow, lessThan(lMid));
        expect(lMid, lessThan(lHigh));
        expect(lHigh, lessThan(lHighest));
      },
    );

    test('preserves white cards on light grey surface', () {
      const roles = GtkColorRoles(
        primary: Color(0xFF3584E4),
        onPrimary: Colors.white,
        surface: Color(0xFFF5F5F5),
        onSurface: Color(0xFF1C1C1C),
        surfaceContainer: Colors.white,
      );

      final scheme = schemeFromRoles(roles);
      expect(scheme.brightness, Brightness.light);
      expect(scheme.surfaceContainer, Colors.white);
      expect(scheme.surfaceContainerHigh, Colors.white);
    });

    test('falls back when contrast of onPrimary/onSurface is below 3:1', () {
      const badRoles = GtkColorRoles(
        primary: Color(0xFF102040),
        onPrimary: Color(0xFF152545),
        surface: Color(0xFF121212),
        onSurface: Color(0xFF1E1E1E),
      );

      final scheme = schemeFromRoles(badRoles);
      expect(scheme.onPrimary, isNot(const Color(0xFF152545)));
      expect(scheme.onSurface, isNot(const Color(0xFF1E1E1E)));
      expect(
        _contrast(scheme.onPrimary, scheme.primary),
        greaterThanOrEqualTo(3.0),
      );
      expect(
        _contrast(scheme.onSurface, scheme.surface),
        greaterThanOrEqualTo(3.0),
      );
    });
  });

  group('snapshotFromGtkPalette', () {
    test(
      'single dark palette sets brightness=dark and seeds light opposite',
      () {
        const palette = GtkCssPalette(
          active: GtkColorRoles(
            primary: Color(0xFFD0BCFF),
            onPrimary: Color(0xFF381E72),
            surface: Color(0xFF141218),
            onSurface: Color(0xFFE6E0E9),
          ),
        );

        final snap = snapshotFromGtkPalette(palette);
        expect(snap.brightness, Brightness.dark);
        expect(snap.source, 'gtk-css');
        expect(snap.dark.surface, const Color(0xFF141218));
        expect(snap.dark.primary, const Color(0xFFD0BCFF));
        expect(snap.light.brightness, Brightness.light);
      },
    );

    test('single light palette sets brightness=light', () {
      const palette = GtkCssPalette(
        active: GtkColorRoles(
          primary: Color(0xFF6750A4),
          onPrimary: Colors.white,
          surface: Color(0xFFFEF7FF),
          onSurface: Color(0xFF1D1B20),
        ),
      );

      final snap = snapshotFromGtkPalette(palette);
      expect(snap.brightness, Brightness.light);
      expect(snap.light.surface, const Color(0xFFFEF7FF));
      expect(snap.dark.brightness, Brightness.dark);
    });

    test('accent-only palette leaves brightness null', () {
      const palette = GtkCssPalette(
        active: GtkColorRoles(primary: Color(0xFF3A86FF)),
      );

      final snap = snapshotFromGtkPalette(palette);
      expect(snap.brightness, isNull);
      expect(snap.light.brightness, Brightness.light);
      expect(snap.dark.brightness, Brightness.dark);
    });

    test(
      'dual @media palette keeps both exact schemes and brightness=null',
      () {
        const palette = GtkCssPalette(
          light: GtkColorRoles(
            primary: Color(0xFF3D5F90),
            surface: Color(0xFFF9F9FF),
            onSurface: Color(0xFF191C20),
          ),
          dark: GtkColorRoles(
            primary: Color(0xFFA7C8FF),
            surface: Color(0xFF111318),
            onSurface: Color(0xFFE2E2E9),
          ),
        );

        final snap = snapshotFromGtkPalette(palette);
        expect(snap.brightness, isNull);
        expect(snap.light.surface, const Color(0xFFF9F9FF));
        expect(snap.dark.surface, const Color(0xFF111318));
      },
    );
  });

  group('resolveThemeMode', () {
    final darkSnap = snapshotFromGtkPalette(
      const GtkCssPalette(
        active: GtkColorRoles(
          primary: Color(0xFFD0BCFF),
          surface: Color(0xFF141218),
          onSurface: Color(0xFFE6E0E9),
        ),
      ),
    );
    final lightSnap = snapshotFromGtkPalette(
      const GtkCssPalette(
        active: GtkColorRoles(
          primary: Color(0xFF6750A4),
          surface: Color(0xFFFEF7FF),
          onSurface: Color(0xFF1D1B20),
        ),
      ),
    );
    final accentOnlySnap = snapshotFromSeed(
      const Color(0xFF3A86FF),
      source: 'portal',
    );

    test('pinned light or dark wins over dot brightness', () {
      const pinnedLight = AppSettings(
        darkTheme: false,
        followSystemBrightness: false,
      );
      const pinnedDark = AppSettings(
        darkTheme: true,
        followSystemBrightness: false,
      );
      expect(resolveThemeMode(pinnedLight, darkSnap), ThemeMode.light);
      expect(resolveThemeMode(pinnedDark, lightSnap), ThemeMode.dark);
    });

    test('unpinned follows dot brightness when present, otherwise system', () {
      const auto = AppSettings(followSystemBrightness: true);
      expect(resolveThemeMode(auto, darkSnap), ThemeMode.dark);
      expect(resolveThemeMode(auto, lightSnap), ThemeMode.light);
      expect(resolveThemeMode(auto, accentOnlySnap), ThemeMode.system);
      expect(resolveThemeMode(auto, null), ThemeMode.system);
    });

    test('resolveSystemBrightness and resolveThemeMode handle watch and expired pin', () {
      expect(
        resolveSystemBrightness(
          platformBrightness: Brightness.light,
          isWatch: true,
        ),
        Brightness.dark,
      );
      expect(
        resolveThemeMode(
          const AppSettings(),
          null,
          platformBrightness: Brightness.light,
          isWatch: true,
        ),
        ThemeMode.dark,
      );

      const pinnedWhileLight = AppSettings(
        darkTheme: true,
        followSystemBrightness: false,
        systemBrightnessAtPin: 'light',
      );
      expect(
        resolveThemeMode(
          pinnedWhileLight,
          null,
          platformBrightness: Brightness.light,
        ),
        ThemeMode.dark,
      );
      const pinnedLightWhileDark = AppSettings(
        darkTheme: false,
        followSystemBrightness: false,
        systemBrightnessAtPin: 'dark',
      );
      // Когда яркость ОС сменилась на light, но снимок GTK ещё не дочитан (snapshotSettled=false), пин не сбрасывается раньше времени.
      expect(
        resolveThemeMode(
          pinnedLightWhileDark,
          null,
          platformBrightness: Brightness.light,
          snapshotSettled: false,
        ),
        ThemeMode.light,
      );
      expect(
        resolveThemeMode(
          const AppSettings(
            darkTheme: false,
            followSystemBrightness: false,
            systemBrightnessAtPin: 'light',
          ),
          null,
          platformBrightness: Brightness.dark,
        ),
        ThemeMode.system,
      );
    });
  });
}
