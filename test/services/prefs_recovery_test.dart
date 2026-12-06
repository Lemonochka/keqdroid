import 'dart:ffi';
import 'dart:io';

import 'package:ffi/ffi.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keqdroid/services/prefs_recovery.dart';
import 'package:keqdroid/utils/off_ui_isolate.dart';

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

int _openExclusiveOnWindows(String path) {
  final ptr = path.toNativeUtf16();
  try {
    final handle = _win32CreateFileW!(ptr, 0x80000000, 0, nullptr, 3, 0x80, 0);
    if (handle == -1) {
      throw StateError('CreateFileW failed for $path');
    }
    return handle;
  } finally {
    calloc.free(ptr);
  }
}

void main() {
  late Directory dir;

  File prefs() => File(
    '${dir.path}${Platform.pathSeparator}'
    'shared_preferences.json',
  );
  File tmpPrefs() => File('${prefs().path}.tmp');
  File backup() => File(
    '${dir.path}${Platform.pathSeparator}'
    'shared_preferences.backup.json',
  );
  File corrupt() => File(
    '${dir.path}${Platform.pathSeparator}'
    'shared_preferences.corrupt.json',
  );

  const goodJson =
      '{"flutter.keqdis_settings":"{\\"themePresetId\\":\\"sakura\\"}"}';
  const otherJson = '{"flutter.keqdis_servers_v2":"[]"}';
  const richBackupJson =
      '{"flutter.keqdis_servers_v2":"[{\\"id\\":\\"s1\\",\\"config\\":\\"vless://u@nl.example:443#NL\\",\\"type\\":\\"manual\\"}]",'
      '"flutter.keqdis_settings":"{\\"themePresetId\\":\\"sakura\\"}"}';

  setUp(() => dir = Directory.systemTemp.createTempSync('prefs_recovery'));
  tearDown(() {
    if (dir.existsSync()) dir.deleteSync(recursive: true);
  });

  test('целый файл не трогает и кладёт рядом бэкап', () {
    prefs().writeAsStringSync(goodJson);

    PrefsRecovery.repairIn(dir);

    expect(prefs().readAsStringSync(), goodJson);
    expect(backup().readAsStringSync(), goodJson);
    expect(corrupt().existsSync(), isFalse);
  });

  test('файл из нулей поднимается из бэкапа, битый остаётся на разбор', () {
    prefs().writeAsBytesSync(List<int>.filled(6248, 0));
    backup().writeAsStringSync(otherJson);

    PrefsRecovery.repairIn(dir);

    expect(prefs().readAsStringSync(), otherJson);
    expect(corrupt().lengthSync(), 6248);
  });

  test('битый файл без бэкапа убирается для чистого старта', () {
    prefs().writeAsStringSync('{"flutter.keqdis_servers_v2":"[{');

    PrefsRecovery.repairIn(dir);

    expect(prefs().existsSync(), isFalse);
    expect(corrupt().existsSync(), isTrue);
  });

  test('пустой файл поднимает бэкап без нулевой копии corrupt', () {
    prefs().writeAsBytesSync(<int>[]);
    backup().writeAsStringSync(goodJson);

    PrefsRecovery.repairIn(dir);

    expect(prefs().readAsStringSync(), goodJson);
    expect(corrupt().existsSync(), isFalse);
  });

  test('нечитаемый как UTF-8 файл считается битым', () {
    prefs().writeAsBytesSync(<int>[0xD0, 0x52, 0xFF, 0xFE, 0x00, 0x9A]);
    backup().writeAsStringSync(goodJson);

    PrefsRecovery.repairIn(dir);

    expect(prefs().readAsStringSync(), goodJson);
  });

  test('валидный JSON вне формата объекта поднимается из бэкапа', () {
    prefs().writeAsStringSync('[]');
    backup().writeAsStringSync(goodJson);

    PrefsRecovery.repairIn(dir);

    expect(prefs().readAsStringSync(), goodJson);
  });

  test('битый файл и битый бэкап удаляют битый основной файл для старта', () {
    prefs().writeAsBytesSync(List<int>.filled(64, 0));
    backup().writeAsBytesSync(List<int>.filled(64, 0));

    PrefsRecovery.repairIn(dir);

    expect(prefs().existsSync(), isFalse);
  });

  test('первый запуск без файлов оставляет папку пустой', () {
    PrefsRecovery.repairIn(dir);

    expect(prefs().existsSync(), isFalse);
    expect(backup().existsSync(), isFalse);
  });

  test('пропавший основной файл при живом бэкапе поднимается из бэкапа', () {
    backup().writeAsStringSync(richBackupJson);

    PrefsRecovery.repairIn(dir);

    expect(prefs().readAsStringSync(), richBackupJson);
    expect(backup().readAsStringSync(), richBackupJson);
    expect(File('${prefs().path}.restore.tmp').existsSync(), isFalse);
  });

  test(
    'прерванное переименование с целым .tmp восстанавливает свежий снимок и бэкап',
    () {
      tmpPrefs().writeAsStringSync(richBackupJson);
      backup().writeAsStringSync(otherJson);

      PrefsRecovery.repairIn(dir);

      expect(prefs().readAsStringSync(), richBackupJson);
      expect(backup().readAsStringSync(), richBackupJson);
      expect(tmpPrefs().existsSync(), isFalse);
    },
  );

  test(
    'пустой слепок после аварийного старта не затирает бэкап с серверами и темой',
    () {
      prefs().writeAsStringSync(
        '{"flutter.keqdis_routes":"[{\\"id\\":\\"def\\",\\"enabled\\":true,\\"content\\":\\"sites\\",\\"sites\\":\\"ru, yandex.ru, vk.com\\",\\"target\\":\\"direct\\"}]","flutter.keqdis_hwid":"abc"}',
      );
      backup().writeAsStringSync(richBackupJson);

      PrefsRecovery.repairIn(dir);

      expect(prefs().readAsStringSync(), richBackupJson);
      expect(backup().readAsStringSync(), richBackupJson);
    },
  );

  test(
    'пользовательские маршруты без серверов распознаются как данные человека и защищены бэкапом',
    () {
      const customRoutesJson =
          '{"flutter.keqdis_routes":"[{\\"id\\":\\"r1\\",\\"enabled\\":true,\\"content\\":\\"sites\\",\\"sites\\":\\"custom.example\\",\\"target\\":\\"vpn\\"}]"}';
      prefs().writeAsStringSync('{"flutter.keqdis_hwid":"abc"}');
      backup().writeAsStringSync(customRoutesJson);

      PrefsRecovery.repairIn(dir);

      expect(prefs().readAsStringSync(), customRoutesJson);
      expect(backup().readAsStringSync(), customRoutesJson);
    },
  );

  test('сознательное удаление серверов пользователем обновляет бэкап', () {
    prefs().writeAsStringSync(otherJson);
    backup().writeAsStringSync(richBackupJson);

    PrefsRecovery.repairIn(dir);

    expect(backup().readAsStringSync(), otherJson);
  });

  test('бэкап снимается через временный файл и не оставляет его рядом', () {
    prefs().writeAsStringSync(goodJson);
    backup().writeAsStringSync(otherJson);

    PrefsRecovery.repairIn(dir);

    expect(backup().readAsStringSync(), goodJson);
    expect(File('${backup().path}.tmp').existsSync(), isFalse);
  });

  test(
    'кратковременная блокировка бэкапа антивирусом на Windows пережидается без потери настроек',
    () async {
      if (!Platform.isWindows) return;
      prefs().writeAsBytesSync(List<int>.filled(512, 0));
      backup().writeAsStringSync(richBackupJson);

      final handle = _openExclusiveOnWindows(backup().path);
      Future<void>.delayed(
        const Duration(milliseconds: 70),
        () => _win32CloseHandle!(handle),
      );

      await PrefsRecovery.repairInAsync(dir);

      expect(prefs().readAsStringSync(), richBackupJson);
      expect(backup().readAsStringSync(), richBackupJson);
    },
  );

  test('заблокированный антивирусом основной файл не удаляется как битый', () {
    if (!Platform.isWindows) return;
    prefs().writeAsStringSync(richBackupJson);
    backup().writeAsStringSync(richBackupJson);

    final handle = _openExclusiveOnWindows(prefs().path);
    try {
      PrefsRecovery.repairIn(dir);
    } finally {
      _win32CloseHandle!(handle);
    }

    expect(prefs().existsSync(), isTrue);
    expect(prefs().readAsStringSync(), richBackupJson);
    expect(backup().readAsStringSync(), richBackupJson);
    expect(corrupt().existsSync(), isFalse);
  });

  test(
    'совпадающий по байтам бэкап не перезаписывается впустую на каждом старте',
    () async {
      prefs().writeAsStringSync(richBackupJson);
      backup().writeAsStringSync(richBackupJson);
      final stamp = DateTime.utc(2025, 1, 2, 3, 4, 5);
      backup().setLastModifiedSync(stamp);

      await PrefsRecovery.repairInAsync(dir);
      expect(backup().lastModifiedSync().toUtc(), stamp);

      PrefsRecovery.repairIn(dir);
      expect(backup().lastModifiedSync().toUtc(), stamp);
    },
  );

  test(
    'интерактивная задача OffUiIsolate обходит очередь фоновых изолятов',
    () async {
      OffUiIsolate.forceRealIsolateForTest = true;
      addTearDown(() => OffUiIsolate.forceRealIsolateForTest = false);

      final bg1 = OffUiIsolate.run(_sleepMs, 220);
      final bg2 = OffUiIsolate.run(_sleepMs, 220);
      await Future<void>.delayed(const Duration(milliseconds: 25));
      final order = <String>[];
      final bg3 = OffUiIsolate.run(_sleepMs, 80).then((_) => order.add('bg3'));
      final interactive = OffUiIsolate.run(
        _sleepMs,
        5,
        userInteractive: true,
      ).then((_) => order.add('ui'));

      await Future.wait([bg1, bg2, bg3, interactive]);
      expect(order.first, 'ui');
      expect(OffUiIsolate.activeCountForTest, 0);
    },
  );
}

int _sleepMs(int ms) {
  sleep(Duration(milliseconds: ms));
  return ms;
}
