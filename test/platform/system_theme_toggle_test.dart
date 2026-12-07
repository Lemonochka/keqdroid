import 'dart:async';
import 'dart:io';

import 'package:dbus/dbus.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keqdroid/app/app.dart';
import 'package:keqdroid/models/app_settings.dart';
import 'package:keqdroid/platform/system_theme_source.dart';
import 'package:keqdroid/providers/providers.dart';
import 'package:keqdroid/providers/system_theme_provider.dart';
import 'package:keqdroid/services/vpn_engine.dart';
import 'package:keqdroid/utils/gtk_css_colors.dart';
import 'package:keqdroid/utils/system_theme.dart';
import 'package:path/path.dart' as p;

import '../helpers/fake_tunnel_backend.dart';
import '../helpers/test_storage.dart';

class _FakeSystemThemeSource implements SystemThemeSource {
  SystemThemeSnapshot? current;
  int readCount = 0;
  int startWatchCount = 0;
  int stopWatchCount = 0;
  void Function()? _listener;

  _FakeSystemThemeSource(this.current);

  void emitChanged() => _listener?.call();

  @override
  bool get shouldRefreshOnVisible => false;

  @override
  Future<SystemThemeSnapshot?> read() async {
    readCount++;
    return current;
  }

  @override
  Future<void> startWatch(void Function() onChanged) async {
    startWatchCount++;
    _listener = onChanged;
  }

  @override
  Future<void> stopWatch() async {
    stopWatchCount++;
    _listener = null;
  }
}

void main() {
  testWidgets(
    'followSystemTheme=false performs zero reads and zero watches from frame 0',
    (tester) async {
      final fake = _FakeSystemThemeSource(
        snapshotFromSeed(const Color(0xFF00AAFF), source: 'accent'),
      );
      final storage = await buildStorageService(
        initialValues: {
          'keqdis_settings': const AppSettings(
            followSystemTheme: false,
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
            systemThemeSourceProvider.overrideWithValue(fake),
          ],
          child: const KeqdroidApp(home: Scaffold(body: SizedBox.expand())),
        ),
      );
      await tester.pump(const Duration(milliseconds: 100));

      expect(fake.startWatchCount, 0);
      expect(fake.readCount, 0);
      expect(fake.stopWatchCount, 0);
    },
  );

  testWidgets(
    'toggling followSystemTheme starts/stops watch, coalesces bursts and defers while hidden in tray',
    (tester) async {
      final first = snapshotFromGtkPalette(
        const GtkCssPalette(
          active: GtkColorRoles(
            primary: Color(0xFFD0BCFF),
            onPrimary: Color(0xFF381E72),
            surface: Color(0xFF141218),
            onSurface: Color(0xFFE6E0E9),
          ),
        ),
      );
      final second = snapshotFromGtkPalette(
        const GtkCssPalette(
          active: GtkColorRoles(
            primary: Color(0xFF006D3B),
            onPrimary: Colors.white,
            surface: Color(0xFFF6FBF3),
            onSurface: Color(0xFF181D18),
          ),
        ),
      );
      final fake = _FakeSystemThemeSource(first);
      final storage = await buildStorageService(
        initialValues: {
          'keqdis_settings': const AppSettings(
            followSystemTheme: false,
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
            systemThemeSourceProvider.overrideWithValue(fake),
          ],
          child: const KeqdroidApp(home: Scaffold(body: SizedBox.expand())),
        ),
      );
      await tester.pump(const Duration(milliseconds: 60));
      final container = ProviderScope.containerOf(
        tester.element(find.byType(Scaffold)),
      );
      expect(fake.startWatchCount, 0);
      expect(fake.readCount, 0);

      // Включаем системные цвета: стартует watch и первичное чтение
      await container
          .read(settingsNotifierProvider.notifier)
          .save(const AppSettings(followSystemTheme: true));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 80));
      expect(fake.startWatchCount, 1);
      expect(fake.readCount, 1);
      expect(
        Theme.of(tester.element(find.byType(Scaffold))).colorScheme.surface,
        const Color(0xFF141218),
      );

      // Пачка событий схлопывается в одно чтение
      fake.current = second;
      fake.emitChanged();
      fake.emitChanged();
      fake.emitChanged();
      await tester.pump(const Duration(milliseconds: 80));
      await tester.pump();
      expect(fake.readCount, 2);
      expect(
        Theme.of(tester.element(find.byType(Scaffold))).colorScheme.surface,
        const Color(0xFFF6FBF3),
      );

      // В трее события только ставят dirty, чтение идёт при показе окна
      container.read(desktopWindowVisibleProvider.notifier).set(false);
      await tester.pump();
      fake.current = first;
      fake.emitChanged();
      await tester.pump(const Duration(milliseconds: 100));
      expect(fake.readCount, 2);

      container.read(desktopWindowVisibleProvider.notifier).set(true);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 80));
      await tester.pump();
      expect(fake.readCount, 3);
      expect(
        Theme.of(tester.element(find.byType(Scaffold))).colorScheme.surface,
        const Color(0xFF141218),
      );

      // Выключаем галочку: autoDispose останавливает наблюдение
      await container
          .read(settingsNotifierProvider.notifier)
          .save(const AppSettings(followSystemTheme: false));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 80));
      expect(fake.stopWatchCount, 1);

      fake.current = second;
      fake.emitChanged();
      await tester.pump(const Duration(milliseconds: 80));
      expect(fake.readCount, 3);
    },
  );

  group('parsePortalAccentValue', () {
    test('parses (ddd), Cosmic ad array, and nested DBusVariant', () {
      expect(
        parsePortalAccentValue(
          DBusStruct(const [DBusDouble(1.0), DBusDouble(0.5), DBusDouble(0.0)]),
        ),
        const Color(0xFFFF8000),
      );
      expect(
        parsePortalAccentValue(
          DBusVariant(DBusVariant(DBusArray.double(const [0.0, 1.0, 0.5]))),
        ),
        const Color(0xFF00FF80),
      );
    });

    test('returns null for out-of-range or malformed values', () {
      expect(
        parsePortalAccentValue(
          DBusStruct(const [
            DBusDouble(-1.0),
            DBusDouble(-1.0),
            DBusDouble(-1.0),
          ]),
        ),
        isNull,
      );
      expect(
        parsePortalAccentValue(DBusArray.double(const [0.5, 0.5])),
        isNull,
      );
      expect(parsePortalAccentValue(const DBusString('red')), isNull);
    });
  });

  test(
    'LinuxSystemThemeSource catches atomic rename, @import edits and symlink target swaps',
    () async {
      final root = await Directory.systemTemp.createTemp('keqdroid_gtk_test_');
      addTearDown(() async {
        try {
          await root.delete(recursive: true);
        } catch (_) {}
      });

      final gtk4 = Directory(p.join(root.path, 'gtk-4.0'))..createSync();
      final externalDir = Directory(p.join(root.path, 'external'))
        ..createSync();

      final gtkCss = File(p.join(gtk4.path, 'gtk.css'));
      gtkCss.writeAsStringSync('''
@define-color accent_bg_color #d0bcff;
@define-color window_bg_color #141218;
@define-color window_fg_color #e6e0e9;
''');

      final source = LinuxSystemThemeSource(
        configDir: root.path,
        enablePortal: false,
      );
      addTearDown(source.stopWatch);

      final snap1 = await source.read();
      expect(snap1!.brightness, Brightness.dark);
      expect(snap1.dark.primary, const Color(0xFFD0BCFF));

      var changed = Completer<void>();
      await source.startWatch(() {
        if (!changed.isCompleted) changed.complete();
      });

      // Атомарная подмена (как Caelestia atomic_write): tmp -> rename
      final tmp = File(p.join(gtk4.path, '.gtk.css.tmp'));
      tmp.writeAsStringSync('''
@define-color accent_bg_color #6750a4;
@define-color window_bg_color #fef7ff;
@define-color window_fg_color #1d1b20;
''');
      tmp.renameSync(gtkCss.path);

      await changed.future.timeout(const Duration(seconds: 3));
      final snap2 = await source.read();
      expect(snap2!.brightness, Brightness.light);
      expect(snap2.light.primary, const Color(0xFF6750A4));

      // @import файла в другом каталоге (как Noctalia / симлинки на доты)
      final imported = File(p.join(externalDir.path, 'colors.css'))
        ..writeAsStringSync('''
@define-color accent_bg_color #3a86ff;
@define-color window_bg_color #101418;
@define-color window_fg_color #e0e6ec;
''');
      gtkCss.writeAsStringSync('@import url("../external/colors.css");\n');
      final snap3 = await source.read();
      expect(snap3!.dark.primary, const Color(0xFF3A86FF));

      changed = Completer<void>();
      final tmpImported = File(p.join(externalDir.path, 'colors.css~'))
        ..writeAsStringSync('''
@define-color accent_bg_color #2ec4b6;
@define-color window_bg_color #101418;
@define-color window_fg_color #e0e6ec;
''');
      tmpImported.renameSync(imported.path);

      await changed.future.timeout(const Duration(seconds: 3));
      final snap4 = await source.read();
      expect(snap4!.dark.primary, const Color(0xFF2EC4B6));
    },
    skip: !Platform.isLinux,
  );

  test(
    'LinuxSystemThemeSource falls back to classic GTK style accent when CSS and portal are absent',
    () async {
      final root = await Directory.systemTemp.createTemp('keqdroid_gtk_fb_');
      addTearDown(() async {
        try {
          await root.delete(recursive: true);
        } catch (_) {}
      });

      final source = LinuxSystemThemeSource(
        configDir: root.path,
        enablePortal: false,
        gtkStyleAccentReader: () async => const Color(0xFFE95420),
      );
      final snap = await source.read();
      expect(snap, isNotNull);
      expect(snap!.source, 'gtk-style');
      expect(snap.brightness, isNull);

      final translucentSource = LinuxSystemThemeSource(
        configDir: root.path,
        enablePortal: false,
        gtkStyleAccentReader: () async => const Color(0x26E95420),
      );
      expect(await translucentSource.read(), isNull);
    },
  );
}
