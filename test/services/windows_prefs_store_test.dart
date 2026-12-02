import 'dart:convert';
import 'dart:ffi';
import 'dart:io';

import 'package:ffi/ffi.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keqdroid/models/app_settings.dart';
import 'package:keqdroid/models/server_item.dart';
import 'package:keqdroid/models/traffic_route.dart';
import 'package:keqdroid/services/prefs_recovery.dart';
import 'package:keqdroid/services/storage_service.dart';
import 'package:keqdroid/services/windows_prefs_store.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_platform_interface.dart';
import 'package:shared_preferences_platform_interface/types.dart';

final int Function(Pointer<Utf16>, int, int, Pointer<Void>, int, int, int)?
_win32CreateFileW = Platform.isWindows
    ? DynamicLibrary.open('kernel32.dll').lookupFunction<
        IntPtr Function(
          Pointer<Utf16>,
          Uint32,
          Uint32,
          Pointer<Void>,
          Uint32,
          Uint32,
          IntPtr,
        ),
        int Function(Pointer<Utf16>, int, int, Pointer<Void>, int, int, int)
      >('CreateFileW')
    : null;

final int Function(int)? _win32CloseHandle = Platform.isWindows
    ? DynamicLibrary.open(
        'kernel32.dll',
      ).lookupFunction<Int32 Function(IntPtr), int Function(int)>('CloseHandle')
    : null;

int _openWin32ShareLock(String path, {required int shareMode}) {
  final ptr = path.toNativeUtf16();
  try {
    final handle = _win32CreateFileW!(
      ptr,
      0x80000000,
      shareMode,
      nullptr,
      3,
      0x80,
      0,
    );
    if (handle == -1) {
      throw StateError('CreateFileW failed for $path');
    }
    return handle;
  } finally {
    calloc.free(ptr);
  }
}

// файл тот же, что писал SharedPreferencesWindows: после обновления приложение должно увидеть свои настройки
void main() {
  late Directory dir;
  File prefsFile() =>
      File('${dir.path}${Platform.pathSeparator}${WindowsPrefsStore.fileName}');
  File backupFile() =>
      File('${dir.path}${Platform.pathSeparator}${PrefsRecovery.backupName}');
  Map<String, Object?> onDisk() =>
      (json.decode(prefsFile().readAsStringSync()) as Map)
          .cast<String, Object?>();
  WindowsPrefsStore store() => WindowsPrefsStore(directory: () async => dir);

  setUp(() => dir = Directory.systemTemp.createTempSync('kq_prefs'));
  tearDown(() {
    SharedPreferences.resetStatic();
    if (dir.existsSync()) dir.deleteSync(recursive: true);
  });

  test('читает файл плагина и отдаёт только свои ключи', () async {
    prefsFile().writeAsStringSync(
      json.encode({
        'flutter.keqdis_active_server': 's1',
        'flutter.keqdis_list': ['a', 'b'],
        'other.key': 1,
      }),
    );

    final all = await store().getAll();

    expect(all, {
      'flutter.keqdis_active_server': 's1',
      'flutter.keqdis_list': ['a', 'b'],
    });
  });

  test('пишет весь набор тем же JSON и не оставляет временный файл', () async {
    prefsFile().writeAsStringSync(json.encode({'flutter.a': 1}));
    final s = store();

    expect(await s.setValue('String', 'flutter.b', 'x'), isTrue);

    expect(onDisk(), {'flutter.a': 1, 'flutter.b': 'x'});
    expect(File('${prefsFile().path}.tmp').existsSync(), isFalse);
  });

  test('частые изменения склеиваются, в файле последнее', () async {
    final s = store();
    final writes = [
      for (var i = 0; i < 50; i++) s.setValue('Int', 'flutter.n', i),
      s.setValue('Bool', 'flutter.flag', true),
    ];
    final results = await Future.wait(writes);

    expect(results, everyElement(isTrue));
    expect(onDisk(), {'flutter.n': 49, 'flutter.flag': true});
  });

  test('удаление и очистка по префиксу не воскрешаются из бэкапа', () async {
    prefsFile().writeAsStringSync(
      json.encode({
        'flutter.keqdis_settings': '{"themePresetId":"sakura"}',
        'flutter.b': 2,
        'other.c': 3,
      }),
    );
    backupFile().writeAsStringSync(prefsFile().readAsStringSync());
    final s = store();

    await s.remove('flutter.b');
    expect(onDisk(), {
      'flutter.keqdis_settings': '{"themePresetId":"sakura"}',
      'other.c': 3,
    });

    await s.clearWithParameters(
      ClearParameters(filter: PreferencesFilter(prefix: 'flutter.')),
    );
    await s.flush();
    expect(onDisk(), {'other.c': 3});

    PrefsRecovery.repairIn(dir);
    expect(onDisk(), {'other.c': 3});
  });

  test('flushInstance ждёт записи, начатой без await', () async {
    final s = store();
    SharedPreferencesStorePlatform.instance = s;

    final pending = s.setValue('String', 'flutter.last', 'exit');
    await WindowsPrefsStore.flushInstance();

    expect(onDisk()['flutter.last'], 'exit');
    await pending;
  });

  test('SharedPreferences видит свои значения и после перезапуска', () async {
    SharedPreferencesStorePlatform.instance = store();
    SharedPreferences.resetStatic();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('keqdis_active_server', 's7');
    await prefs.setStringList('keqdis_ids', ['x', 'y']);

    SharedPreferencesStorePlatform.instance = store();
    SharedPreferences.resetStatic();
    final again = await SharedPreferences.getInstance();

    expect(again.getString('keqdis_active_server'), 's7');
    expect(again.getStringList('keqdis_ids'), ['x', 'y']);
  });

  test(
    'настройка в трее без перезапуска обновляет бэкап и переживает обнуление файла при ребуте ПК',
    () async {
      Future<StorageService> boot() async {
        SharedPreferencesStorePlatform.instance = store();
        SharedPreferences.resetStatic();
        await PrefsRecovery.repairInAsync(dir);
        return StorageService(await SharedPreferences.getInstance());
      }

      final first = await boot();
      await first.getRoutes();
      await first.flush();
      await WindowsPrefsStore.flushInstance();

      final inTray = await boot();
      await inTray.saveSettings(
        const AppSettings(darkTheme: false, themePresetId: 'sakura'),
      );
      final added = ServerItem.fromRaw(
        'vless://11111111-1111-1111-1111-111111111111@nl.example.com:443#NL',
      );
      await inTray.saveServers([added]);
      await inTray.setActiveServerId(added.id);
      await inTray.saveRoutes([
        const TrafficRoute(
          id: 'r1',
          sites: 'example.org',
          target: RouteTarget.direct,
        ),
      ]);
      await inTray.flush();
      await WindowsPrefsStore.flushInstance();
      expect(backupFile().existsSync(), isTrue);

      prefsFile().writeAsBytesSync(
        List<int>.filled(prefsFile().lengthSync(), 0),
      );

      final afterReboot = await boot();
      expect((await afterReboot.getServers()).single.address, 'nl.example.com');
      expect(afterReboot.getActiveServerId(), added.id);
      expect((await afterReboot.getRoutes()).single.sites, 'example.org');
      final settings = await afterReboot.getSettings();
      expect(settings.themePresetId, 'sakura');
      expect(settings.darkTheme, isFalse);
    },
  );

  test(
    'блокировка чтения антивирусом при старте и FILE_SHARE_READ при записи пережидаются без потери данных',
    () async {
      if (!Platform.isWindows) return;
      prefsFile().writeAsStringSync(
        json.encode({
          'flutter.keqdis_settings': '{"themePresetId":"sakura"}',
          'flutter.keqdis_active_server': 's1',
        }),
      );

      final readLock = _openWin32ShareLock(prefsFile().path, shareMode: 0);
      Future<void>.delayed(
        const Duration(milliseconds: 70),
        () => _win32CloseHandle!(readLock),
      );
      final s = store();
      final loaded = await s.getAll();
      expect(loaded['flutter.keqdis_active_server'], 's1');

      final saveLock = _openWin32ShareLock(prefsFile().path, shareMode: 1);
      Future<void>.delayed(
        const Duration(milliseconds: 60),
        () => _win32CloseHandle!(saveLock),
      );
      expect(
        await s.setValue('String', 'flutter.keqdis_active_server', 's2'),
        isTrue,
      );
      expect(onDisk()['flutter.keqdis_active_server'], 's2');
      expect(File('${prefsFile().path}.tmp').existsSync(), isFalse);
    },
  );
}
